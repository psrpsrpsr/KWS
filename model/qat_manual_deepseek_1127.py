# Copyright (c) 2023 Qualcomm Technologies, Inc.
# All Rights Reserved.

import os
import argparse
import numpy as np
import torch
import torch.nn.functional as F
from torch.utils.data import DataLoader
from tqdm import tqdm

from bcresnet import BCResNets
from utils import SpeechCommand, Padding, Preprocess


class QuantizationTester:
    def __init__(self, args):
        """
        量化测试器初始化
        
        Args:
            args: 包含配置参数的对象
        """
        self.__dict__.update(vars(args))
        self.device = torch.device("cuda:%d" % self.gpu if torch.cuda.is_available() else "cpu")
        self._load_data()
        self._load_model()
        
    def _load_data(self):
        """加载测试数据"""
        print("加载测试数据...")
        
        # 数据目录设置
        base_dir = "../data/speech_commands_v0.01"
        test_dir = base_dir.replace("commands", "commands_test_set")
        if self.ver == 2:
            base_dir = base_dir.replace("v0.01", "v0.02")
            test_dir = test_dir.replace("v0.01", "v0.02")
        
        noise_dir = "%s/_background_noise_" % base_dir

        # 数据转换 - 直接使用Padding，不需要transforms.Compose
        transform = Padding()  # 直接实例化Padding类
        
        # 加载测试数据集
        self.test_dataset = SpeechCommand(test_dir, self.ver, transform=transform)
        self.test_loader = DataLoader(self.test_dataset, batch_size=100, num_workers=0)
        
        # 预处理
        self.preprocess_test = Preprocess(noise_dir, self.device)
        
        print(f"测试数据数量: {len(self.test_dataset)}")

    def _load_model(self):
        """加载模型"""
        print(f"加载模型: BC-ResNet-{self.tau} on data v0.0{self.ver}")
        self.model = BCResNets(int(self.tau * 8)).to(self.device)
        
        # 加载预训练权重
        if hasattr(self, 'model_path') and os.path.exists(self.model_path):
            print(f"加载模型权重: {self.model_path}")
            checkpoint = torch.load(self.model_path, map_location=self.device)
            
            # 处理不同的checkpoint格式
            if isinstance(checkpoint, dict):
                if 'model_state_dict' in checkpoint:
                    state_dict = checkpoint['model_state_dict']
                elif 'state_dict' in checkpoint:
                    state_dict = checkpoint['state_dict']
                else:
                    state_dict = checkpoint
            else:
                state_dict = checkpoint
                
            self.model.load_state_dict(state_dict)
            print("模型权重加载成功")
        else:
            print("警告: 未找到模型权重文件，使用随机初始化模型")

    def test_model(self, model, loader, augment=False):
        """
        测试模型性能
        
        Args:
            model: 要测试的模型
            loader: 数据加载器
            augment: 是否使用数据增强
            
        Returns:
            float: 测试准确率
        """
        model.eval()
        true_count = 0.0
        num_testdata = float(len(loader.dataset))
        
        with torch.no_grad():
            for inputs, labels in tqdm(loader, desc="测试进度"):
                inputs = inputs.to(self.device)
                labels = labels.to(self.device)
                inputs = self.preprocess_test(inputs, labels=labels, is_train=False, augment=augment)
                outputs = model(inputs)
                prediction = torch.argmax(outputs, dim=-1)
                true_count += torch.sum(prediction == labels).detach().cpu().numpy()
                
        acc = true_count / num_testdata * 100.0  # percentage
        return acc

    def manual_quantize_parameters(self, state_dict, bits=8):
        """
        手动量化模型所有参数（权重和偏置）
        
        Args:
            state_dict: 原始模型的状态字典
            bits: 量化位数，默认8位
            
        Returns:
            dict: 量化后的状态字典
        """
        quantized_state_dict = {}
        
        for name, param in state_dict.items():
            # 量化所有参数（权重和偏置）
            if param.dim() >= 1:  # 所有一维及以上的参数都量化
                param_data = param.data.cpu().numpy()
                
                # 计算量化参数
                min_val = param_data.min()
                max_val = param_data.max()
                
                # 计算整数位和小数位
                int_bits = int(np.ceil(np.log2(max(abs(min_val), abs(max_val)) + 1e-8)))
                frac_bits = max(0, bits - 1 - int_bits)  # 留1位给符号位
                
                # 量化参数
                scale = 2 ** frac_bits
                quant_param = np.round(param_data * scale)
                
                # 限制在量化范围内
                max_val_range = 2 ** (bits - 1) - 1
                min_val_range = -2 ** (bits - 1)
                quant_param = np.clip(quant_param, min_val_range, max_val_range)
                
                # 反量化回原始范围
                dequant_param = quant_param / scale
                
                # 转换回tensor
                quantized_state_dict[name] = torch.from_numpy(dequant_param).to(param.dtype).to(param.device)
                
                # 打印量化信息
                param_type = "权重" if "weight" in name else "偏置" if "bias" in name else "参数"
                print(f"量化 {param_type} {name}: 范围 [{min_val:.6f}, {max_val:.6f}], {frac_bits}小数位")
                
            else:
                # 处理0维参数（理论上不应该有，但为了安全）
                quantized_state_dict[name] = param
        
        return quantized_state_dict

    def get_model_size(self, model):
        """计算模型大小(MB)"""
        param_size = 0
        for param in model.parameters():
            param_size += param.nelement() * param.element_size()
        buffer_size = 0
        for buffer in model.buffers():
            buffer_size += buffer.nelement() * buffer.element_size()
        
        size_all_mb = (param_size + buffer_size) / 1024**2
        return size_all_mb

    def save_truly_quantized_model(self, model, save_path, bits=8):
        """保存真正的量化模型（整数存储）"""
        quantized_state_dict = {}
        quantization_info = {}  # 存储量化参数
        
        print(f"\n开始保存真正的{bits}位量化模型...")
        
        for name, param in model.state_dict().items():
            if param.dim() >= 1:  # 量化所有一维及以上的参数
                param_data = param.data.cpu().numpy()
                
                # 计算量化参数
                min_val = param_data.min()
                max_val = param_data.max()
                
                int_bits = int(np.ceil(np.log2(max(abs(min_val), abs(max_val)) + 1e-8)))
                frac_bits = max(0, bits - 1 - int_bits)
                scale = 2 ** frac_bits
                
                # 真正的量化（存储整数）
                quant_param = np.round(param_data * scale)
                max_val_range = 2 ** (bits - 1) - 1
                min_val_range = -2 ** (bits - 1)
                quant_param = np.clip(quant_param, min_val_range, max_val_range)
                
                # 存储整数和量化参数
                if bits == 8:
                    quantized_state_dict[name] = torch.from_numpy(quant_param.astype(np.int8))
                elif bits == 16:
                    quantized_state_dict[name] = torch.from_numpy(quant_param.astype(np.int16))
                elif bits == 4:
                    # 对于4位量化，我们需要特殊处理
                    quantized_state_dict[name] = torch.from_numpy(quant_param.astype(np.int8))
                else:
                    quantized_state_dict[name] = torch.from_numpy(quant_param.astype(np.int32))
                    
                quantization_info[name] = {
                    'scale': scale,
                    'original_dtype': str(param.dtype),
                    'original_shape': param.shape,
                    'bits': bits
                }
                
                param_type = "权重" if "weight" in name else "偏置" if "bias" in name else "参数"
                print(f"保存量化{param_type} {name}: 使用{bits}位整数存储")
            else:
                # 不量化的参数保持原样（理论上不会有这种情况）
                quantized_state_dict[name] = param
    
        # 保存量化模型和参数
        torch.save({
            'quantized_state_dict': quantized_state_dict,
            'quantization_info': quantization_info,
            'bits': bits,
            'model_config': {
                'tau': self.tau,
                'ver': self.ver
            }
        }, save_path)
        
        # 计算实际压缩大小
        original_size = self.get_model_size(model)
        quantized_size = os.path.getsize(save_path) / 1024**2  # 实际文件大小
        
        print(f"真正量化模型已保存到: {save_path}")
        print(f"原始模型大小: {original_size:.2f} MB")
        print(f"量化模型大小: {quantized_size:.2f} MB")
        print(f"实际压缩比例: {original_size/quantized_size:.2f}x")
        
        return quantized_size

    def load_truly_quantized_model(self, model_path):
        """加载真正量化的模型"""
        print(f"加载真正量化的模型: {model_path}")
        checkpoint = torch.load(model_path, map_location=self.device)
        
        # 创建新模型
        model = BCResNets(int(self.tau * 8)).to(self.device)
        state_dict = model.state_dict()
        
        # 反量化过程
        quantized_state_dict = checkpoint['quantized_state_dict']
        quantization_info = checkpoint['quantization_info']
        
        for name, param in state_dict.items():
            if name in quantization_info:
                # 这是量化过的参数，需要反量化
                quant_info = quantization_info[name]
                int_param = quantized_state_dict[name].float()  # 转换为浮点数进行反量化
                dequant_param = int_param / quant_info['scale']
                state_dict[name].data.copy_(dequant_param)
                
                param_type = "权重" if "weight" in name else "偏置" if "bias" in name else "参数"
                print(f"加载并反量化{param_type} {name}")
            elif name in quantized_state_dict:
                # 非量化参数直接复制（理论上不会有这种情况）
                state_dict[name].data.copy_(quantized_state_dict[name])
    
        model.load_state_dict(state_dict)
        print("真正量化模型加载成功")
        return model

    def analyze_quantization(self, original_model, quant_model, original_acc, quantized_acc, bits=8, true_quantized_size=None):
        """分析量化效果"""
        print("\n" + "="*60)
        print("手动量化效果分析")
        print("="*60)
        print(f"原始FP32模型精度: {original_acc:.2f}%")
        print(f"量化后模型精度: {quantized_acc:.2f}%")
        print(f"精度损失: {original_acc - quantized_acc:.2f}%")
        
        # 模型大小比较（模拟量化）
        original_size = self.get_model_size(original_model)
        quantized_size = self.get_model_size(quant_model)
        
        print(f"\n模拟量化存储大小:")
        print(f"原始模型大小: {original_size:.2f} MB")
        print(f"量化后模型大小: {quantized_size:.2f} MB")
        print(f"存储压缩比例: {original_size/quantized_size:.2f}x")
        
        # 真正量化的大小比较
        if true_quantized_size is not None:
            print(f"\n真正量化存储大小:")
            print(f"原始模型大小: {original_size:.2f} MB")
            print(f"真正量化模型大小: {true_quantized_size:.2f} MB")
            print(f"实际压缩比例: {original_size/true_quantized_size:.2f}x")
        
        # 计算理论压缩比（基于位宽）
        total_bits_original = 0
        total_bits_quantized = 0
        weight_params_count = 0
        bias_params_count = 0
        total_params_count = 0
        
        for name, param in original_model.named_parameters():
            total_params_count += param.numel()
            if 'weight' in name:
                total_bits_original += param.numel() * 32  # FP32是32位
                total_bits_quantized += param.numel() * bits  # 量化后使用指定位数
                weight_params_count += param.numel()
            elif 'bias' in name:
                total_bits_original += param.numel() * 32
                total_bits_quantized += param.numel() * bits  # 偏置也使用相同的量化位数
                bias_params_count += param.numel()
            else:
                total_bits_original += param.numel() * 32
                total_bits_quantized += param.numel() * 32  # 其他参数保持32位
        
        theoretical_compression = total_bits_original / total_bits_quantized
        
        print(f"\n理论压缩比分析:")
        print(f"权重参数数量: {weight_params_count}")
        print(f"偏置参数数量: {bias_params_count}")
        print(f"总参数数量: {total_params_count}")
        print(f"原始模型位宽: {total_bits_original/8/1024:.2f} KB")
        print(f"量化模型位宽: {total_bits_quantized/8/1024:.2f} KB")
        print(f"理论压缩比例: {theoretical_compression:.2f}x")
        print(f"注意: 理论压缩基于{bits}位权重和{bits}位偏置")
        
        # 计算参数量化误差
        print("\n逐层量化误差分析:")
        total_error = 0
        total_params = 0
        
        for (orig_name, orig_param), (quant_name, quant_param) in \
            zip(original_model.named_parameters(), quant_model.named_parameters()):
            
            if orig_param.dim() >= 1:  # 所有一维及以上的参数
                error = torch.mean(torch.abs(orig_param - quant_param)).item()
                relative_error = error / (torch.mean(torch.abs(orig_param)).item() + 1e-8)
                total_error += error * orig_param.numel()
                total_params += orig_param.numel()
                
                param_type = "权重" if "weight" in orig_name else "偏置" if "bias" in orig_name else "参数"
                print(f"{param_type} {orig_name:40} 平均误差: {error:.6f} | 相对误差: {relative_error:.4f}")
        
        if total_params > 0:
            avg_error = total_error / total_params
            print(f"\n参数平均量化误差: {avg_error:.6f}")

    def run_quantization_test(self, bits=8, save_path=None, save_true_quant=True):
        """运行完整的量化测试流程"""
        print("开始手动参数量化测试...")
        
        # 1. 测试原始模型性能
        print("测试原始FP32模型性能...")
        original_acc = self.test_model(self.model, self.test_loader, augment=False)
        print(f"原始FP32模型测试精度: {original_acc:.2f}%")
        
        # 2. 手动量化所有参数
        print(f"\n开始{bits}位参数量化（权重和偏置）...")
        quantized_state_dict = self.manual_quantize_parameters(self.model.state_dict(), bits=bits)
        
        # 3. 创建新模型并加载量化后的参数
        quant_model = BCResNets(int(self.tau * 8)).to(self.device)
        quant_model.load_state_dict(quantized_state_dict)
        
        # 4. 测试量化后模型性能
        print(f"\n测试{bits}位量化模型性能...")
        quantized_acc = self.test_model(quant_model, self.test_loader, augment=False)
        print(f"{bits}位量化模型测试精度: {quantized_acc:.2f}%")
        
        # 5. 保存真正量化模型（可选）
        true_quantized_size = None
        if save_true_quant and save_path:
            true_quant_path = save_path.replace('.pth', f'_true_quant_{bits}bit.pth')
            true_quantized_size = self.save_truly_quantized_model(quant_model, true_quant_path, bits=bits)
            
            # 验证真正量化模型可以正确加载
            print("\n验证真正量化模型加载...")
            loaded_model = self.load_truly_quantized_model(true_quant_path)
            loaded_acc = self.test_model(loaded_model, self.test_loader, augment=False)
            print(f"加载的量化模型测试精度: {loaded_acc:.2f}%")
        
        # 6. 保存模拟量化模型（可选）
        if save_path and not save_true_quant:
            torch.save(quant_model.state_dict(), save_path)
            print(f"模拟量化模型已保存到: {save_path}")
        
        # 7. 分析量化效果
        self.analyze_quantization(self.model, quant_model, original_acc, quantized_acc, bits, true_quantized_size)
        
        return quant_model, quantized_acc


def main():
    """主函数"""
    parser = argparse.ArgumentParser(description='手动参数量化测试')
    parser.add_argument("--model_path", required=True, help="预训练模型路径", type=str)
    parser.add_argument("--ver", default=1, help="google speech command set version", type=int, choices=[1, 2])
    parser.add_argument("--tau", default=1, help="model size", type=float, choices=[1, 1.5, 2, 3, 6, 8])
    parser.add_argument("--gpu", default=0, help="gpu device id", type=int)
    parser.add_argument("--bits", default=8, help="量化位数", type=int, choices=[4, 8, 16])
    parser.add_argument("--save_path", help="量化模型保存路径", type=str, default=None)
    parser.add_argument("--true_quant", action="store_true", help="是否保存真正的量化模型（整数存储）")
    
    args = parser.parse_args()
    
    # 检查模型文件是否存在
    if not os.path.exists(args.model_path):
        print(f"错误: 模型文件 {args.model_path} 不存在")
        return
    
    print("=" * 60)
    print("手动参数量化测试配置:")
    print(f"模型路径: {args.model_path}")
    print(f"数据版本: v{args.ver}")
    print(f"模型大小: tau={args.tau}")
    print(f"量化位数: {args.bits}位")
    print(f"设备: {args.gpu}")
    print(f"真正量化存储: {args.true_quant}")
    print("=" * 60)
    
    # 创建量化测试器并运行测试
    tester = QuantizationTester(args)
    quant_model, quantized_acc = tester.run_quantization_test(
        bits=args.bits, 
        save_path=args.save_path,
        save_true_quant=args.true_quant
    )
    
    print(f"\n{'='*60}")
    print(f"量化测试完成! 最终量化精度: {quantized_acc:.2f}%")
    print(f"{'='*60}")


if __name__ == "__main__":
    main()